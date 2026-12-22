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

@Suite("SQLiteSyncStore Layer B encryption and v12 migration")
struct SQLiteSyncStoreEncryptionTests {
    @Test("persisted headers, bodies, and legacy recovery rows use BRV1 encryption without plaintext leakage")
    func persistedPayloadsAreEncrypted() throws {
        try withDatabase { url in
            let cipher = LocalStoreCipher.ephemeral()
            let secretSubject = "ConfidentialProjectHeliosSubject"
            let secretSnippet = "ConfidentialProjectHeliosSnippet"
            let secretBody = "ConfidentialProjectHeliosBodyContent"
            let secretRecoverySubject = "ConfidentialQuarantinedRecoverySubject"

            do {
                let store = try SQLiteSyncStore(databaseURL: url, cipher: cipher)
                try store.ensureAccount(id: "acct-enc")
                let header = Self.makeHeader(
                    uid: 10,
                    subject: secretSubject,
                    snippet: secretSnippet,
                    hasAttachments: true
                )
                try store.upsertHeaders([header], accountID: "acct-enc")
                try store.storeBody(
                    Data("From: alice@example.test\r\nSubject: \(secretSubject)\r\n\r\n\(secretBody)\r\n".utf8),
                    accountID: "acct-enc",
                    messageID: header.id
                )
                let legacyHeader = Self.makeHeader(
                    uid: 99,
                    subject: secretRecoverySubject,
                    snippet: "QuarantinedSnippet"
                )
                try store.storeIMAPSnapshot(
                    IMAPMailboxHeaderCacheSnapshot(headers: [legacyHeader], uidValidity: 42),
                    accountID: "acct-enc",
                    folderID: "INBOX",
                    importingLegacy: true
                )
            }

            // Inspect raw SQLite column bytes directly.
            let rawHeaderBlob = try readBlob(
                url,
                "SELECT header_json FROM message_headers WHERE account_id = 'acct-enc' AND uid = 10;"
            )
            #expect(LocalStoreCipher.isEncrypted(rawHeaderBlob))
            #expect(rawHeaderBlob.range(of: Data(secretSubject.utf8)) == nil)
            #expect(rawHeaderBlob.range(of: Data(secretSnippet.utf8)) == nil)

            let rawBodyBlob = try readBlob(
                url,
                "SELECT raw_source FROM message_bodies WHERE account_id = 'acct-enc' AND message_id = 'INBOX:10';"
            )
            #expect(LocalStoreCipher.isEncrypted(rawBodyBlob))
            #expect(rawBodyBlob.range(of: Data(secretBody.utf8)) == nil)

            let rawRecoveryText = try readText(
                url,
                "SELECT header_json FROM imap_legacy_recovery WHERE account_id = 'acct-enc' AND message_id = 'INBOX:99';"
            )
            #expect(LocalStoreCipher.isEncryptedString(rawRecoveryText))
            #expect(!rawRecoveryText.contains(secretRecoverySubject))

            // Reopen with the same cipher and confirm full round-trip + FTS5 + attachment index query.
            let reopened = try SQLiteSyncStore(databaseURL: url, cipher: cipher)
            let loadedHeaders = reopened.headers(accountID: "acct-enc", folderID: "INBOX", limit: 10, offset: 0)
            #expect(loadedHeaders.count == 1)
            #expect(loadedHeaders.first?.subject == secretSubject)
            #expect(loadedHeaders.first?.snippet == secretSnippet)
            #expect(loadedHeaders.first?.hasAttachments == true)

            let loadedBody = try #require(reopened.body(accountID: "acct-enc", messageID: "INBOX:10"))
            #expect(String(decoding: loadedBody, as: UTF8.self).contains(secretBody))

            let maybeRecovery = try reopened.legacyRecoveryHeader(accountID: "acct-enc", messageID: "INBOX:99")
            let loadedRecovery = try #require(maybeRecovery)
            #expect(loadedRecovery.subject == secretRecoverySubject)

            let attachmentMatches = try reopened.selectIMAPHeaders(
                .attachmentsOrCachedBodies,
                accountID: "acct-enc",
                folderID: "INBOX"
            )
            #expect(attachmentMatches.map(\.id) == ["INBOX:10"])

            let ftsMatches = reopened.searchHeaders(
                SearchQuery(text: secretBody),
                accountID: "acct-enc",
                limit: 10
            )
            #expect(ftsMatches.map(\.id) == ["INBOX:10"])
        }
    }

    @Test("v11 plaintext database upgrades cleanly to v12, preserves attachment queries, and re-encrypts on write")
    func legacyV11PlaintextUpgradeAndReEncryption() throws {
        try withDatabase { url in
            try seedLegacyV11PlaintextDatabase(at: url)

            let cipher = LocalStoreCipher.ephemeral()
            let store = try SQLiteSyncStore(databaseURL: url, cipher: cipher)
            #expect(store.currentSchemaVersion == 12)
            #expect(try scalar(url, "PRAGMA user_version;") == 12)

            // Legacy plaintext rows remain readable transparently.
            let allHeaders = store.headers(accountID: "acct-legacy", folderID: "INBOX", limit: 10, offset: 0)
            #expect(Set(allHeaders.map(\.id)) == ["INBOX:1", "INBOX:2"])
            #expect(allHeaders.first(where: { $0.id == "INBOX:1" })?.subject == "LegacyAttachmentSubject")

            // Backfilled has_attachments column makes attachment query return only INBOX:1 (plus any cached body).
            let attachmentSelection = try store.selectIMAPHeaders(
                .attachmentsOrCachedBodies,
                accountID: "acct-legacy",
                folderID: "INBOX"
            )
            #expect(attachmentSelection.map(\.id) == ["INBOX:1"])
            #expect(try scalar(
                url,
                "SELECT has_attachments FROM message_headers WHERE account_id = 'acct-legacy' AND uid = 1;"
            ) == 1)
            #expect(try scalar(
                url,
                "SELECT has_attachments FROM message_headers WHERE account_id = 'acct-legacy' AND uid = 2;"
            ) == 0)

            let legacyBody = try #require(store.body(accountID: "acct-legacy", messageID: "INBOX:1"))
            #expect(String(decoding: legacyBody, as: UTF8.self).contains("LegacyPlaintextBody"))

            let maybeLegacyRecovery = try store.legacyRecoveryHeader(accountID: "acct-legacy", messageID: "INBOX:77")
            let legacyRecovery = try #require(maybeLegacyRecovery)
            #expect(legacyRecovery.subject == "LegacyPlaintextRecovery")

            // Next write re-encrypts the header and body with BRV1 while preserving has_attachments query parity.
            let updatedHeader = Self.makeHeader(
                uid: 1,
                subject: "ReEncryptedAttachmentSubject",
                hasAttachments: true
            )
            try store.upsertHeaders([updatedHeader], accountID: "acct-legacy")
            try store.storeBody(
                Data("From: alice@example.test\r\n\r\nReEncryptedBodyPayload\r\n".utf8),
                accountID: "acct-legacy",
                messageID: "INBOX:1"
            )

            let rawHeaderAfterWrite = try readBlob(
                url,
                "SELECT header_json FROM message_headers WHERE account_id = 'acct-legacy' AND uid = 1;"
            )
            #expect(LocalStoreCipher.isEncrypted(rawHeaderAfterWrite))
            #expect(rawHeaderAfterWrite.range(of: Data("ReEncryptedAttachmentSubject".utf8)) == nil)

            let rawBodyAfterWrite = try readBlob(
                url,
                "SELECT raw_source FROM message_bodies WHERE account_id = 'acct-legacy' AND message_id = 'INBOX:1';"
            )
            #expect(LocalStoreCipher.isEncrypted(rawBodyAfterWrite))
            #expect(rawBodyAfterWrite.range(of: Data("ReEncryptedBodyPayload".utf8)) == nil)

            let postWriteAttachments = try store.selectIMAPHeaders(
                .attachmentsOrCachedBodies,
                accountID: "acct-legacy",
                folderID: "INBOX"
            )
            #expect(postWriteAttachments.map(\.id) == ["INBOX:1"])
        }
    }

    @Test("an IMAP cache accepts new pages again when its local encryption key is gone")
    func replacedEncryptionKeyAcceptsNewPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brev-sync-new-key-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("sync.sqlite")
        let keyA = try LocalStoreCipher(rawKeyData: Data(repeating: 0xA1, count: 32))
        let keyB = try LocalStoreCipher(rawKeyData: Data(repeating: 0xB2, count: 32))
        let account = BrevAccount(id: "imap:reader@example.test", displayName: "Reader", emailAddress: "reader@example.test")
        let page = IMAPHeaderPageWrite(
            folderID: "INBOX", pageToken: nil,
            headers: [Self.makeHeader(uid: 1, subject: "Rent"), Self.makeHeader(uid: 2, subject: "Holiday")],
            uidValidity: 7, highestModSeq: 40, nextPageToken: nil
        )
        do {
            let engine = try BrevSyncEngine(databaseURL: url, cipher: keyA)
            try await engine.storeIMAPPage(page, account: account)
            await engine.storeOriginalRawMessage(Data("Subject: Rent\r\n\r\nOldBodyText".utf8), for: "INBOX:1", account: account)
            try await engine.storeIMAPSnapshot(
                IMAPMailboxHeaderCacheSnapshot(
                    headers: [Self.makeHeader(uid: 9, folder: "Sent", subject: "Old")],
                    uidValidity: 3
                ),
                folderID: "Sent", account: account, importingLegacy: true
            )
        }

        let engine = try BrevSyncEngine(databaseURL: url, cipher: keyB)
        // The old watermark would hide the mail that is no longer readable.
        #expect(try await engine.imapHeaderMetadata(folderID: "INBOX", account: account) == nil)
        #expect(await engine.search(SearchQuery(text: "OldBodyText"), account: account).isEmpty)
        #expect(try await !engine.hasPendingIMAPRecovery(folderID: "Sent", account: account))
        try await engine.storeIMAPPage(page, account: account)
        await engine.storeOriginalRawMessage(Data("Subject: Rent\r\n\r\nNewBodyText".utf8), for: "INBOX:1", account: account)
        let snapshot = try #require(try await engine.imapHeaderSnapshot(folderID: "INBOX", account: account))
        #expect(Set(snapshot.headers.map(\.subject)) == ["Rent", "Holiday"])
        #expect(await engine.cachedOriginalRawMessage(for: "INBOX:1", account: account)
            .map { String(decoding: $0, as: UTF8.self).contains("NewBodyText") } == true)
    }

    @Test("wrong key and tampered BRV1 blobs fail closed across all sync store reads")
    func wrongKeyAndTamperingFailClosed() throws {
        try withDatabase { url in
            let writerCipher = LocalStoreCipher.ephemeral()
            let wrongCipher = LocalStoreCipher.ephemeral()

            do {
                let store = try SQLiteSyncStore(databaseURL: url, cipher: writerCipher)
                try store.ensureAccount(id: "acct-fc")
                let header = Self.makeHeader(uid: 5, subject: "ProtectedSecret", hasAttachments: true)
                try store.upsertHeaders([header], accountID: "acct-fc")
                try store.storeBody(Data("SecretRawBody".utf8), accountID: "acct-fc", messageID: "INBOX:5")
                try store.storeIMAPSnapshot(
                    IMAPMailboxHeaderCacheSnapshot(
                        headers: [Self.makeHeader(uid: 6, subject: "QuarantinedSecret")],
                        uidValidity: 9
                    ),
                    accountID: "acct-fc",
                    folderID: "INBOX",
                    importingLegacy: true
                )
            }

            // Reopen with the wrong key: throwing reads throw decryptionFailed; non-throwing reads fail closed to nil/empty.
            let wrongStore = try SQLiteSyncStore(databaseURL: url, cipher: wrongCipher)
            #expect(throws: LocalStoreCipherError.decryptionFailed) {
                _ = try wrongStore.headersByID(["INBOX:5"], accountID: "acct-fc", folderID: "INBOX")
            }
            #expect(throws: LocalStoreCipherError.decryptionFailed) {
                _ = try wrongStore.selectIMAPHeaders(.attachmentsOrCachedBodies, accountID: "acct-fc", folderID: "INBOX")
            }
            #expect(throws: LocalStoreCipherError.decryptionFailed) {
                _ = try wrongStore.bodyStrict(accountID: "acct-fc", messageID: "INBOX:5")
            }
            #expect(throws: LocalStoreCipherError.decryptionFailed) {
                _ = try wrongStore.legacyRecoveryHeader(accountID: "acct-fc", messageID: "INBOX:6")
            }
            #expect(wrongStore.body(accountID: "acct-fc", messageID: "INBOX:5") == nil)
            #expect(wrongStore.headers(accountID: "acct-fc", folderID: "INBOX", limit: 10, offset: 0).isEmpty)

            // Tamper with persisted header and body blobs; original key must also fail closed.
            var headerBytes = try readBlob(
                url,
                "SELECT header_json FROM message_headers WHERE account_id = 'acct-fc' AND uid = 5;"
            )
            headerBytes[headerBytes.count - 1] ^= 0xFF
            try updateBlob(
                url,
                "UPDATE message_headers SET header_json = ? WHERE account_id = 'acct-fc' AND uid = 5;",
                blob: headerBytes
            )

            var bodyBytes = try readBlob(
                url,
                "SELECT raw_source FROM message_bodies WHERE account_id = 'acct-fc' AND message_id = 'INBOX:5';"
            )
            bodyBytes[bodyBytes.count - 1] ^= 0xFF
            try updateBlob(
                url,
                "UPDATE message_bodies SET raw_source = ? WHERE account_id = 'acct-fc' AND message_id = 'INBOX:5';",
                blob: bodyBytes
            )

            let originalStore = try SQLiteSyncStore(databaseURL: url, cipher: writerCipher)
            #expect(throws: LocalStoreCipherError.decryptionFailed) {
                _ = try originalStore.headersByID(["INBOX:5"], accountID: "acct-fc", folderID: "INBOX")
            }
            #expect(throws: LocalStoreCipherError.decryptionFailed) {
                _ = try originalStore.bodyStrict(accountID: "acct-fc", messageID: "INBOX:5")
            }
            #expect(originalStore.body(accountID: "acct-fc", messageID: "INBOX:5") == nil)
        }
    }

    // MARK: - Helpers

    private static func makeHeader(
        uid: Int,
        folder: String = "INBOX",
        subject: String,
        snippet: String = "Snippet",
        hasAttachments: Bool = false
    ) -> MessageHeader {
        MessageHeader(
            id: "\(folder):\(uid)",
            threadID: "thread-\(uid)",
            folderID: folder,
            from: Correspondent(name: "Alice", email: "alice@example.test"),
            to: [Correspondent(name: "Bob", email: "bob@example.test")],
            subject: subject,
            snippet: snippet,
            date: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + uid * 60)),
            hasAttachments: hasAttachments
        )
    }

    private func seedLegacyV11PlaintextDatabase(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let ddl = """
        PRAGMA foreign_keys = ON;
        CREATE TABLE accounts (id TEXT PRIMARY KEY, created_at INTEGER NOT NULL);
        CREATE TABLE folder_sync_state (
            account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            folder_id TEXT NOT NULL,
            uid_validity INTEGER,
            highest_mod_seq INTEGER,
            uid_next INTEGER,
            last_sync_date INTEGER,
            sync_tier INTEGER NOT NULL DEFAULT 0,
            next_page_token TEXT,
            PRIMARY KEY (account_id, folder_id)
        );
        CREATE TABLE message_headers (
            account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            folder_id TEXT NOT NULL,
            uid INTEGER NOT NULL,
            message_id TEXT NOT NULL,
            date_ts INTEGER NOT NULL,
            is_dirty INTEGER NOT NULL DEFAULT 0,
            header_json BLOB NOT NULL,
            PRIMARY KEY (account_id, folder_id, uid)
        );
        CREATE INDEX idx_msg_message_id ON message_headers (account_id, message_id);
        CREATE INDEX idx_msg_date ON message_headers (account_id, folder_id, date_ts DESC);
        CREATE INDEX idx_imap_attachment_headers
            ON message_headers(account_id, folder_id, json_extract(CAST(header_json AS TEXT), '$.hasAttachments'));
        CREATE INDEX idx_msg_dirty ON message_headers (account_id, message_id) WHERE is_dirty = 1;
        CREATE TABLE message_bodies (
            account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            message_id TEXT NOT NULL,
            raw_source BLOB NOT NULL,
            fetched_at INTEGER NOT NULL,
            size_bytes INTEGER NOT NULL,
            original_bytes INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (account_id, message_id)
        );
        CREATE VIRTUAL TABLE message_search USING fts5(
            account_id UNINDEXED, message_id UNINDEXED, folder_id UNINDEXED,
            subject, snippet, participants, body,
            subject_normalized, snippet_normalized, participants_normalized, body_normalized
        );
        CREATE TABLE message_search_index (
            account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            message_id TEXT NOT NULL,
            folder_id TEXT NOT NULL,
            fts_rowid INTEGER NOT NULL,
            PRIMARY KEY (account_id, message_id)
        );
        CREATE INDEX idx_message_search_folder ON message_search_index (account_id, folder_id);
        CREATE VIRTUAL TABLE attachment_search USING fts5(
            account_id UNINDEXED, message_id UNINDEXED, folder_id UNINDEXED, attachment_id UNINDEXED,
            name, content, content_normalized
        );
        CREATE TABLE conversation_links (
            account_id TEXT NOT NULL, folder_id TEXT NOT NULL, uid INTEGER NOT NULL, identifier TEXT NOT NULL,
            PRIMARY KEY(account_id, folder_id, uid, identifier),
            FOREIGN KEY(account_id, folder_id, uid) REFERENCES message_headers(account_id, folder_id, uid) ON DELETE CASCADE
        );
        CREATE INDEX idx_conversation_identifier ON conversation_links(account_id, identifier, folder_id, uid);
        CREATE TABLE imap_page_windows (
            account_id TEXT NOT NULL, folder_id TEXT NOT NULL, page_key TEXT NOT NULL, uid INTEGER NOT NULL,
            PRIMARY KEY (account_id, folder_id, page_key, uid),
            FOREIGN KEY (account_id, folder_id) REFERENCES folder_sync_state(account_id, folder_id) ON DELETE CASCADE,
            FOREIGN KEY (account_id, folder_id, uid) REFERENCES message_headers(account_id, folder_id, uid) ON DELETE CASCADE
        );
        CREATE INDEX idx_imap_window_header ON imap_page_windows(account_id, folder_id, uid);
        CREATE TABLE imap_legacy_imports (
            account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            folder_id TEXT NOT NULL,
            PRIMARY KEY (account_id, folder_id)
        );
        CREATE TABLE imap_legacy_recovery (
            account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            folder_id TEXT NOT NULL,
            message_id TEXT NOT NULL,
            header_json TEXT,
            uid_validity INTEGER,
            header_confirmed INTEGER NOT NULL DEFAULT 0,
            source_confirmed INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (account_id, message_id)
        );
        CREATE INDEX idx_imap_recovery_folder ON imap_legacy_recovery(account_id, folder_id, header_confirmed);
        INSERT INTO accounts (id, created_at) VALUES ('acct-legacy', 1700000000);
        PRAGMA user_version = 11;
        """
        try #require(sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        let withAttachment = Self.makeHeader(uid: 1, subject: "LegacyAttachmentSubject", hasAttachments: true)
        let withoutAttachment = Self.makeHeader(uid: 2, subject: "LegacyPlainSubject", hasAttachments: false)

        for (uid, header) in [(1, withAttachment), (2, withoutAttachment)] {
            let jsonData = try encoder.encode(header)
            var stmt: OpaquePointer?
            try #require(sqlite3_prepare_v2(
                db,
                "INSERT INTO message_headers (account_id, folder_id, uid, message_id, date_ts, is_dirty, header_json) VALUES ('acct-legacy', 'INBOX', ?, ?, ?, 0, ?);",
                -1, &stmt, nil
            ) == SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(uid))
            sqlite3_bind_text(stmt, 2, header.id, -1, transient)
            sqlite3_bind_int64(stmt, 3, Int64(header.date.timeIntervalSince1970))
            _ = jsonData.withUnsafeBytes { bytes in
                sqlite3_bind_blob(stmt, 4, bytes.baseAddress, Int32(jsonData.count), transient)
            }
            try #require(sqlite3_step(stmt) == SQLITE_DONE)
        }

        let rawBody = Data("From: legacy@example.test\r\n\r\nLegacyPlaintextBody\r\n".utf8)
        var bodyStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO message_bodies (account_id, message_id, raw_source, fetched_at, size_bytes, original_bytes) VALUES ('acct-legacy', 'INBOX:1', ?, 1700000000, ?, 1);",
            -1, &bodyStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(bodyStmt) }
        _ = rawBody.withUnsafeBytes { bytes in
            sqlite3_bind_blob(bodyStmt, 1, bytes.baseAddress, Int32(rawBody.count), transient)
        }
        sqlite3_bind_int64(bodyStmt, 2, Int64(rawBody.count))
        try #require(sqlite3_step(bodyStmt) == SQLITE_DONE)

        let recoveryHeader = Self.makeHeader(uid: 77, subject: "LegacyPlaintextRecovery")
        let recoveryJSON = try String(decoding: encoder.encode(recoveryHeader), as: UTF8.self)
        var recStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO imap_legacy_recovery (account_id, folder_id, message_id, header_json, uid_validity) VALUES ('acct-legacy', 'INBOX', 'INBOX:77', ?, 1);",
            -1, &recStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(recStmt) }
        sqlite3_bind_text(recStmt, 1, recoveryJSON, -1, transient)
        try #require(sqlite3_step(recStmt) == SQLITE_DONE)
    }

    private func withDatabase(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brev-sync-enc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root.appendingPathComponent("sync.sqlite"))
    }

    private func scalar(_ url: URL, _ sql: String) throws -> Int64 {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_step(stmt) == SQLITE_ROW)
        return sqlite3_column_int64(stmt, 0)
    }

    private func readBlob(_ url: URL, _ sql: String) throws -> Data {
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

    private func readText(_ url: URL, _ sql: String) throws -> String {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_step(stmt) == SQLITE_ROW)
        let text = try #require(sqlite3_column_text(stmt, 0))
        return String(cString: text)
    }

    private func updateBlob(_ url: URL, _ sql: String, blob: Data) throws {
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
}
