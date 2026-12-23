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

/// Opens a database written by the v0.3.0 store (schema 11, no encryption) with the current store.
@Suite("Sync store upgrade from v0.3.0")
struct SyncStoreUpgradeFromV030Tests {
    private static let account = "imap:ola@example.test"

    @Test("keeps every row readable, before and after a reopen")
    func keepsEveryRow() throws {
        try withV030Database { url in
            let tables = [
                "accounts", "folder_sync_state", "message_headers", "message_bodies", "message_search",
                "message_search_index", "attachment_search", "conversation_links", "imap_page_windows",
                "imap_legacy_imports", "imap_legacy_recovery"
            ]
            let before = try tables.map { try Self.scalar(url, "SELECT COUNT(*) FROM \($0);") }
            #expect(try Self.scalar(url, "PRAGMA user_version;") == 11)
            #expect(!before.contains(0))

            // The second pass uses another key, as after moving to a new device. Plaintext rows need no key.
            for byte in [0xA1, 0xB2] as [UInt8] {
                let store = try SQLiteSyncStore(
                    databaseURL: url, cipher: LocalStoreCipher(rawKeyData: Data(repeating: byte, count: 32))
                )
                #expect(try Self.scalar(url, "PRAGMA user_version;") == 12)
                #expect(try tables.map { try Self.scalar(url, "SELECT COUNT(*) FROM \($0);") } == before)
                try expectMail(in: store)
                try expectSyncPosition(in: store)
                try expectSearch(in: store)
            }
        }
    }

    @Test("new mail is stored next to v0.3.0 mail without losing local changes")
    func addsNewMail() throws {
        try withV030Database { url in
            let store = try SQLiteSyncStore(databaseURL: url, cipher: .ephemeral())
            let new = MessageHeader(
                id: "INBOX:9", threadID: "new@example.test", folderID: "INBOX",
                from: Correspondent(name: nil, email: "ny@example.test"), subject: "Ny melding", snippet: "",
                date: Date(timeIntervalSince1970: 1_797_000_000)
            )
            try store.upsertHeaders([new], accountID: Self.account)
            let headers = store.headers(accountID: Self.account, folderID: "INBOX", limit: 10, offset: 0)
            #expect(headers.map(\.subject) == ["Ny melding", "Eldre melding", "Møte", "Faktura"])
            #expect(store.dirtyMessageIDs(accountID: Self.account) == ["INBOX:2"])
        }
    }

    private func expectMail(in store: SQLiteSyncStore) throws {
        let snapshot = try #require(try store.imapSnapshot(accountID: Self.account, folderID: "INBOX"))
        #expect(Set(snapshot.headers.map(\.subject)) == ["Faktura", "Møte", "Eldre melding"])
        #expect(snapshot.uidValidity == 7 && snapshot.highestModSeq == 9_007_199_254_740_993)
        #expect(snapshot.firstPageHeaderIDs == ["INBOX:1", "INBOX:2"])
        #expect(snapshot.pageHeaderIDsByToken["1"] == ["INBOX:3"])

        let invoice = try #require(snapshot.headers.first { $0.id == "INBOX:1" })
        #expect(invoice.from == Correspondent(name: "Kari Nordmann", email: "kari@example.test"))
        #expect(invoice.internalDate == Date(timeIntervalSince1970: 1_796_120_500))
        #expect(invoice.hasAttachments && invoice.labels == ["\\Important"] && invoice.references?.isEmpty == true)
        let meeting = try #require(snapshot.headers.first { $0.id == "INBOX:2" })
        #expect(!meeting.isRead && meeting.isFlagged && meeting.flagColor == .orange)
        #expect(meeting.inReplyTo == "root@example.test")

        #expect(store.originalBody(accountID: Self.account, messageID: "INBOX:1")
            == Data("Subject: Faktura\r\n\r\nVedlagt faktura for husleie\r\n".utf8))
        #expect(store.body(accountID: Self.account, messageID: "INBOX:2")
            == Data("Subject: Møte\r\n\r\nLatin: ".utf8) + Data([0xE6, 0xF8, 0xE5]))
        #expect(store.originalBody(accountID: Self.account, messageID: "INBOX:2") == nil)
    }

    private func expectSyncPosition(in store: SQLiteSyncStore) throws {
        // A flag change that had not reached the server yet.
        #expect(store.dirtyMessageIDs(accountID: Self.account) == ["INBOX:2"])
        let archive = try #require(store.syncState(accountID: Self.account, folderID: "Archive"))
        #expect(archive.uidValidity == 11 && archive.highestModSeq == 12 && archive.uidNext == 13)
        #expect(archive.lastSyncDate == Date(timeIntervalSince1970: 1_796_100_000) && archive.syncTier == .uidScan)
        // Mail imported from the older file cache, still waiting for the server to confirm it.
        #expect(try store.hasPendingIMAPRecovery(accountID: Self.account, folderID: "Sent"))
        #expect(try store.legacyRecoveryHeader(accountID: Self.account, messageID: "Sent:40")?.subject
            == "Sendt før oppgradering")
    }

    private func expectSearch(in store: SQLiteSyncStore) throws {
        let search = { store.searchHeaders(SearchQuery(text: $0), accountID: Self.account, limit: 10).map(\.id) }
        #expect(search("husleie") == ["INBOX:1"])
        #expect(search("eldre") == ["INBOX:3"])
        #expect(store.matchingAttachmentMessageIDs(SearchQuery(text: "kontonummer"), accountID: Self.account) == ["INBOX:1"])
        // Attachment filtering reads a column that v0.3.0 did not have.
        #expect(try store.selectIMAPHeaders(.attachmentsOrCachedBodies, accountID: Self.account, folderID: "INBOX")
            .map(\.id).sorted() == ["INBOX:1", "INBOX:2"])
        let related = try store.conversationCandidates(
            identifier: "root@example.test", source: MailSourceID(accountID: Self.account, mailboxID: Self.account), limit: 10
        )
        #expect(related.count == 2)
    }

    private func withV030Database(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-sync-v030-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sync.sqlite")
        let fixture = try #require(Bundle.module.url(forResource: "sync-v0.3.0", withExtension: "sql", subdirectory: "Fixtures"))
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        let result = try sqlite3_exec(database, String(contentsOf: fixture, encoding: .utf8), nil, nil, nil)
        sqlite3_close(database)
        try #require(result == SQLITE_OK)
        try body(url)
    }

    private static func scalar(_ url: URL, _ sql: String) throws -> Int {
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        try #require(sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_step(statement) == SQLITE_ROW)
        return Int(sqlite3_column_int64(statement, 0))
    }
}
