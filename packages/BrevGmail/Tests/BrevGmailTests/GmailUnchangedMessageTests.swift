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

@Suite("Unchanged Gmail messages")
struct GmailUnchangedMessageTests {
    private static let accountID = "gmail-api:perf-user"

    @Test("apply skips re-encrypting and rewriting unchanged encrypted rows while updating changed rows")
    func applySkipsReEncryptingUnchangedMessages() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-unchanged-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("unchanged.sqlite")
        let cipher = LocalStoreCipher.ephemeral()
        let store = try SQLiteGmailAccountStore(databaseURL: url, cipher: cipher)
        let messages = (0 ..< 20).map { Self.makeMessage(index: $0) }
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: Self.accountID,
            state: GmailAccountState(accountID: Self.accountID, emailAddress: "u@example.org", historyID: "1"),
            labels: Self.defaultLabels,
            messages: messages
        ))

        let blobsBefore = Self.rawMessageBlobs(databaseURL: url, accountID: Self.accountID)
        #expect(blobsBefore.count == 20)

        var updated = messages
        updated[3] = GmailMessage(
            id: messages[3].id,
            threadID: messages[3].threadID,
            labelIDs: ["INBOX"],
            snippet: "Updated snippet for msg 3",
            historyID: "2",
            internalDate: messages[3].internalDate,
            sizeEstimate: messages[3].sizeEstimate,
            payload: messages[3].payload
        )
        updated[17] = GmailMessage(
            id: messages[17].id,
            threadID: messages[17].threadID,
            labelIDs: ["INBOX", "UNREAD", "Label_Work"],
            snippet: messages[17].snippet,
            historyID: "2",
            internalDate: messages[17].internalDate,
            sizeEstimate: messages[17].sizeEstimate,
            payload: messages[17].payload
        )

        try await store.apply(GmailStoreDelta(
            accountID: Self.accountID,
            upsertedMessages: updated,
            historyID: "2"
        ))

        let blobsAfter = Self.rawMessageBlobs(databaseURL: url, accountID: Self.accountID)
        let changedIDs: Set<String> = [messages[3].id, messages[17].id]
        for message in messages {
            if changedIDs.contains(message.id) {
                #expect(blobsAfter[message.id] != blobsBefore[message.id])
            } else {
                #expect(blobsAfter[message.id] == blobsBefore[message.id])
            }
        }
        #expect(try await store.message(accountID: Self.accountID, messageID: messages[3].id)?.snippet
            == "Updated snippet for msg 3")
        #expect(try await store.messageLabelIDs(accountID: Self.accountID, messageID: messages[17].id)
            == ["INBOX", "Label_Work", "UNREAD"])
    }

    private static let defaultLabels = [
        GmailLabel(id: "INBOX", name: "Inbox", type: "system"),
        GmailLabel(id: "UNREAD", name: "Unread", type: "system"),
        GmailLabel(id: "Label_Work", name: "Work", type: "user")
    ]

    private static func makeMessage(index: Int) -> GmailMessage {
        let id = String(format: "msg-%06d", index)
        let timestampMs = 1_750_000_000_000 + Int64(index) * 60000
        let labels = index.isMultiple(of: 2) ? ["INBOX", "UNREAD"] : ["INBOX", "Label_Work"]
        return GmailMessage(
            id: id,
            threadID: "thr-\(index / 2)",
            labelIDs: labels,
            snippet: "Synthetic cached message preview number \(index) for SQLite performance testing.",
            historyID: "\(1000 + index)",
            internalDate: "\(timestampMs)",
            sizeEstimate: 4096,
            payload: GmailMessagePart(headers: [
                GmailMessageHeader(name: "From", value: "Sender \(index % 50) <sender\(index % 50)@example.org>"),
                GmailMessageHeader(name: "To", value: "perf@example.org"),
                GmailMessageHeader(name: "Subject", value: "Quarterly update item #\(index)")
            ])
        )
    }

    private static func rawMessageBlobs(databaseURL: URL, accountID: String) -> [String: Data] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let db
        else { return [:] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT message_id, message_json FROM gmail_messages WHERE account_id = ?;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, accountID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        var result: [String: Data] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let idC = sqlite3_column_text(stmt, 0),
               let bytes = sqlite3_column_blob(stmt, 1) {
                let id = String(cString: idC)
                result[id] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
            }
        }
        return result
    }
}
