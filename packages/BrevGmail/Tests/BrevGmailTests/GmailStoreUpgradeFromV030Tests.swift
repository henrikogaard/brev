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

/// Opens a database written by the v0.3.0 store (schema 6, no encryption) with the current store.
@Suite("Gmail store upgrade from v0.3.0")
struct GmailStoreUpgradeFromV030Tests {
    private static let account = "gmail-api:101"
    private static let otherAccount = "gmail-api:202"
    private static let due = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("keeps every row readable, before and after a reopen")
    func keepsEveryRow() async throws {
        try await withV030Database { url in
            let tables = [
                "gmail_accounts", "gmail_labels", "gmail_messages", "gmail_message_labels", "gmail_bodies",
                "gmail_raw_sources", "gmail_attachments", "gmail_staged_drafts", "gmail_staged_attachments",
                "gmail_scheduled_sends"
            ]
            let before = try tables.map { try Self.scalar(url, "SELECT COUNT(*) FROM \($0);") }
            #expect(try Self.scalar(url, "PRAGMA user_version;") == 6)
            #expect(!before.contains(0))

            // The second pass uses another key, as after moving to a new device. Plaintext rows need no key.
            for byte in [0xA1, 0xB2] as [UInt8] {
                let cipher = try LocalStoreCipher(rawKeyData: Data(repeating: byte, count: 32))
                var losses: [LocalStoreRecoveryLoss] = []
                let store = try SQLiteGmailAccountStore(databaseURL: url, cipher: cipher) { losses += $0 }
                #expect(try Self.scalar(url, "PRAGMA user_version;") == 8)
                #expect(try tables.map { try Self.scalar(url, "SELECT COUNT(*) FROM \($0);") } == before)
                #expect(losses.isEmpty)
                try await expectMail(in: store)
                try await expectComposeState(in: store)
            }
        }
    }

    @Test("sends what v0.3.0 had scheduled, without repeating an interrupted delivery")
    func scheduledSends() async throws {
        try await withV030Database { url in
            let store = try SQLiteGmailAccountStore(databaseURL: url, cipher: .ephemeral())
            try await store.recoverInterruptedScheduledSends(accountID: Self.account)
            let sends = try await store.scheduledSends(accountID: Self.account)
            #expect(sends.map(\.id) == ["s-waiting", "s-retry", "s-review", "s-delivering"])
            #expect(sends.map(\.subject) == sends.map { "Planlagt \($0.id)" })
            #expect(sends.map(\.state) == [.waiting, .waiting, .needsReview, .needsReview])
            #expect(sends[1].nextAttemptAt == Self.due.addingTimeInterval(900))
            #expect(sends[2].lastError == "Offline")

            for id in ["s-waiting", "s-retry"] {
                let claimed = try await store.claimScheduledSend(
                    accountID: Self.account, draftID: id, now: Self.due.addingTimeInterval(7200)
                )
                let attempt = try #require(claimed)
                #expect(attempt.draft.htmlBody == "<p>\(id)</p>")
                #expect(attempt.rawMIME == Data("Subject: Planlagt \(id)\r\n\r\n\(id)\r\n".utf8))
            }
        }
    }

    @Test("a rewritten draft is encrypted while older rows stay readable")
    func rewrittenDraft() async throws {
        try await withV030Database { url in
            let store = try SQLiteGmailAccountStore(databaseURL: url, cipher: .ephemeral())
            var draft = try #require(try await store.draft(accountID: Self.account, draftID: "draft-local"))
            draft.subject = "Endret"
            try await store.setDraft(draft, accountID: Self.account)
            #expect(try await store.draft(accountID: Self.account, draftID: "draft-local")?.subject == "Endret")
            #expect(try await store.draft(accountID: Self.account, draftID: "r-77")?.subject == "Re: Faktura")
            let encrypted = "SELECT COUNT(*) FROM gmail_staged_drafts WHERE substr(draft_json, 1, 4) = X'42525631';"
            #expect(try Self.scalar(url, encrypted) == 1)
        }
    }

    private func expectMail(in store: SQLiteGmailAccountStore) async throws {
        for (id, email, history) in [
            (Self.account, "ola@example.test", "1001"), (Self.otherAccount, "jobb@example.test", "2002")
        ] {
            let state = try #require(try await store.accountState(accountID: id))
            #expect(state.emailAddress == email && state.historyID == history)
            #expect(state.lastFullSyncAt == Date(timeIntervalSince1970: 1_796_000_000))
            #expect(state.lastDeltaSyncAt == Date(timeIntervalSince1970: 1_796_100_000))

            let label = try #require(try await store.labels(accountID: id).first { $0.id == "Label_1" })
            #expect(label.name == "Kvitteringer/2026" && label.labelListVisibility == "labelShow")
            #expect(label.color == GmailLabelColor(textColor: "#ffffff", backgroundColor: "#16a765"))

            // The undated message is ordered by its Date header, which v0.3.0 did not store separately.
            let inbox = try await store.messages(accountID: id, labelID: "INBOX", offset: 0, limit: 10)
            #expect(inbox.map(\.id) == ["m-1", "m-2"])
            let message = try #require(try await store.message(accountID: id, messageID: "m-1"))
            #expect(message.labelIDs == ["INBOX", "UNREAD", "Label_1"])
            #expect(message.snippet == "Snippet Faktura")
            #expect(message.payload?.headers.first { $0.name == "Subject" }?.value == "Faktura")
            #expect(message.payload?.parts.first?.filename == "faktura.pdf")
        }
        #expect(try await store.cachedBody(accountID: Self.account, messageID: "m-1")?.plainText == "Beløp 100 kr")
        #expect(try await store.cachedRawSource(accountID: Self.account, messageID: "m-1")
            == "Subject: Faktura\r\n\r\nBeløp 100 kr\r\n")
        #expect(try await store.cachedRawMessageData(accountID: Self.account, messageID: "m-2")
            == Data("Subject: Svar\r\n\r\nLatin: ".utf8) + Data([0xE6, 0xF8, 0xE5]))
        #expect(try await store.cachedAttachment(accountID: Self.account, attachmentID: "gmail-attachment:m-1:1")
            == Data("%PDF-1.4\n".utf8))
        #expect(try await store.cachedAttachment(accountID: Self.account, attachmentID: "older-attachment-id")
            == Data("other".utf8))
    }

    private func expectComposeState(in store: SQLiteGmailAccountStore) async throws {
        let local = try #require(try await store.draft(accountID: Self.account, draftID: "draft-local"))
        #expect(local.remoteID == nil && local.subject == "Aldri lagret" && local.htmlBody == "<p>Bare her</p>")
        #expect(local.to == [Correspondent(name: "Kari", email: "kari@example.test")])
        #expect(local.attachmentIDs == ["stage-1", "stage-2"])
        let saved = try #require(try await store.draft(accountID: Self.account, draftID: "r-77"))
        #expect(saved.id == "draft-saved" && saved.threadID == "t-1" && saved.inReplyToMessageID == "<m-1@example.test>")

        let offer = try #require(try await store.attachment(accountID: Self.account, attachmentID: "stage-1"))
        #expect(offer.draftID == "draft-local" && offer.filename == "tilbud.pdf" && offer.data == Data("%PDF-tilbud".utf8))
        let logo = try #require(try await store.attachment(accountID: Self.account, attachmentID: "stage-2"))
        #expect(logo.isInline && logo.contentID == "logo@brev" && logo.data == Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF]))
        #expect(try await store.scheduledSends(accountID: Self.account).count == 4)
    }

    private func withV030Database(_ body: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-v030-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("gmail.sqlite")
        let fixture = try #require(Bundle.module.url(forResource: "gmail-v0.3.0", withExtension: "sql", subdirectory: "Fixtures"))
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        let result = try sqlite3_exec(database, String(contentsOf: fixture, encoding: .utf8), nil, nil, nil)
        sqlite3_close(database)
        try #require(result == SQLITE_OK)
        try await body(url)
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
