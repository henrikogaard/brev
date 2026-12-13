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
import Testing

@Suite("Cache-only attachment text reads in SQLiteSyncStore and InMemorySyncStore (Slice 8)")
struct AttachmentTextReadTests {
    private static func databaseURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-attach-read-\(UUID().uuidString).sqlite")
    }

    private static func removeDatabase(at url: URL) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
    }

    @Test("SQLiteSyncStore reads indexed attachment text by message and searches while excluding Trash/Spam")
    func sqliteReadAndSearchExcludesTrashSpam() async throws {
        let url = Self.databaseURL()
        defer { Self.removeDatabase(at: url) }

        let store = try SQLiteSyncStore(databaseURL: url)
        try store.indexAttachmentText(
            accountID: "acc-1",
            messageID: "m1",
            folderID: "inbox",
            attachmentID: "att-b",
            name: "Q4-Invoice.pdf",
            text: "Invoice total: 14,500 NOK due December 20, 2026."
        )
        try store.indexAttachmentText(
            accountID: "acc-1",
            messageID: "m1",
            folderID: "inbox",
            attachmentID: "att-a",
            name: "Appendix.txt",
            text: "Contract appendix clause 4.2."
        )
        try store.indexAttachmentText(
            accountID: "acc-1",
            messageID: "m-trash",
            folderID: "trash",
            attachmentID: "att-t",
            name: "Deleted-Invoice.pdf",
            text: "Invoice total: 99,000 NOK."
        )
        try store.indexAttachmentText(
            accountID: "acc-2",
            messageID: "m1",
            folderID: "inbox",
            attachmentID: "att-other",
            name: "OtherAccount.pdf",
            text: "Invoice for another account."
        )

        let byMessage = store.indexedAttachmentTexts(accountID: "acc-1", messageID: "m1")
        #expect(byMessage.map(\.filename) == ["Appendix.txt", "Q4-Invoice.pdf"])
        #expect(byMessage[1].text.contains("14,500 NOK"))

        let hits = store.searchIndexedAttachments(
            accountID: "acc-1",
            query: "Invoice",
            excludedFolderIDs: ["trash", "spam"],
            limit: 10
        )
        #expect(hits.count == 1)
        #expect(hits[0].messageID == "m1")
        #expect(hits[0].filename == "Q4-Invoice.pdf")

        // Also verify protocol-witness dispatch through SyncStoreProtocol existential.
        let existential: any SyncStoreProtocol = store
        let viaProtocol = await existential.indexedAttachmentTexts(accountID: "acc-1", messageID: "m1")
        #expect(viaProtocol.map(\.filename) == ["Appendix.txt", "Q4-Invoice.pdf"])
        let searchedViaProtocol = await existential.searchIndexedAttachments(
            accountID: "acc-1",
            query: "Invoice",
            excludedFolderIDs: ["trash", "spam"],
            limit: 10
        )
        #expect(searchedViaProtocol.map(\.messageID) == ["m1"])
    }

    @Test("InMemorySyncStore returns message attachments and filters excluded folders in search")
    func inMemoryReadAndSearch() async throws {
        let store = InMemorySyncStore()
        try await store.indexAttachmentText(
            accountID: "acc-1",
            messageID: "m1",
            folderID: "inbox",
            attachmentID: "a1",
            name: "Contract.pdf",
            text: "Signed Master Services Agreement."
        )
        try await store.indexAttachmentText(
            accountID: "acc-1",
            messageID: "m-spam",
            folderID: "spam",
            attachmentID: "a2",
            name: "Promo.pdf",
            text: "Master Services spam offer."
        )

        let perMessage = await store.indexedAttachmentTexts(accountID: "acc-1", messageID: "m1")
        #expect(perMessage.map(\.filename) == ["Contract.pdf"])

        let matches = await store.searchIndexedAttachments(
            accountID: "acc-1",
            query: "Master Services",
            excludedFolderIDs: ["trash", "spam"],
            limit: 5
        )
        #expect(matches.map(\.messageID) == ["m1"])
    }

    @Test("SQLiteSyncStore filters excluded Trash/Spam folders in SQL before LIMIT so Trash hits cannot crowd out Inbox matches")
    func sqliteExclusionAppliedBeforeLimit() throws {
        let url = Self.databaseURL()
        defer { Self.removeDatabase(at: url) }

        let store = try SQLiteSyncStore(databaseURL: url)
        for i in 0 ..< 10 {
            try store.indexAttachmentText(
                accountID: "acc-1",
                messageID: "trash-\(i)",
                folderID: "trash",
                attachmentID: "att-t-\(i)",
                name: "A\(i)-Invoice.pdf",
                text: "Invoice total due from vendor"
            )
        }
        try store.indexAttachmentText(
            accountID: "acc-1",
            messageID: "inbox-valid",
            folderID: "inbox",
            attachmentID: "att-ok",
            name: "Z-Inbox-Invoice.pdf",
            text: "Invoice total due from vendor"
        )

        let hits = store.searchIndexedAttachments(
            accountID: "acc-1",
            query: "Invoice",
            excludedFolderIDs: ["trash", "spam"],
            limit: 2
        )
        #expect(hits.map(\.messageID) == ["inbox-valid"])
        #expect(hits.map(\.filename) == ["Z-Inbox-Invoice.pdf"])
    }

    @Test("SQLiteSyncStore applies allowedFolderID and allowedMessageIDs in SQL before LIMIT")
    func sqliteScopePredicatesAppliedBeforeLimit() throws {
        let url = Self.databaseURL()
        defer { Self.removeDatabase(at: url) }

        let store = try SQLiteSyncStore(databaseURL: url)
        for i in 0 ..< 8 {
            try store.indexAttachmentText(
                accountID: "acc-1",
                messageID: "other-\(i)",
                folderID: "inbox",
                attachmentID: "att-o-\(i)",
                name: "A\(i)-Contract.pdf",
                text: "Contract renewal terms"
            )
        }
        try store.indexAttachmentText(
            accountID: "acc-1",
            messageID: "scoped-sender-msg",
            folderID: "inbox",
            attachmentID: "att-s",
            name: "Z-Target-Contract.pdf",
            text: "Contract renewal terms"
        )
        try store.indexAttachmentText(
            accountID: "acc-1",
            messageID: "scoped-folder-msg",
            folderID: "contracts",
            attachmentID: "att-f",
            name: "Z-Folder-Contract.pdf",
            text: "Contract renewal terms"
        )

        let byMessageIDs = store.searchIndexedAttachments(
            accountID: "acc-1",
            query: "Contract",
            excludedFolderIDs: ["trash", "spam"],
            allowedFolderID: nil,
            allowedMessageIDs: ["scoped-sender-msg"],
            limit: 2
        )
        #expect(byMessageIDs.map(\.messageID) == ["scoped-sender-msg"])
        #expect(byMessageIDs.map(\.filename) == ["Z-Target-Contract.pdf"])

        let byFolder = store.searchIndexedAttachments(
            accountID: "acc-1",
            query: "Contract",
            excludedFolderIDs: ["trash", "spam"],
            allowedFolderID: "contracts",
            allowedMessageIDs: nil,
            limit: 2
        )
        #expect(byFolder.map(\.messageID) == ["scoped-folder-msg"])
        #expect(byFolder.map(\.filename) == ["Z-Folder-Contract.pdf"])
    }

    @Test(
        "searchIndexedAttachments excludes moved-to-Trash message IDs before applying LIMIT (both small and >400 exclusion sets)"
    )
    func searchExcludesMovedToTrashMessageIDsBeforeLimit() throws {
        let url = Self.databaseURL()
        defer { Self.removeDatabase(at: url) }

        let store = try SQLiteSyncStore(databaseURL: url)
        // Five alphabetically earlier attachments still indexed under "INBOX" (matching Gmail move semantics).
        for i in 1 ... 5 {
            try store.indexAttachmentText(
                accountID: "acc-gmail",
                messageID: "trashed-msg-\(i)",
                folderID: "INBOX",
                attachmentID: "att-t-\(i)",
                name: "A\(i)-Invoice.pdf",
                text: "Quarterly invoice renewal terms"
            )
        }
        try store.indexAttachmentText(
            accountID: "acc-gmail",
            messageID: "valid-inbox-msg",
            folderID: "INBOX",
            attachmentID: "att-valid",
            name: "Z-Valid-Invoice.pdf",
            text: "Quarterly invoice renewal terms"
        )

        let smallExcluded = Set((1 ... 5).map { "trashed-msg-\($0)" })
        let smallHits = store.searchIndexedAttachments(
            accountID: "acc-gmail",
            query: "Invoice",
            excludedFolderIDs: ["TRASH", "SPAM"],
            excludedMessageIDs: smallExcluded,
            allowedFolderID: nil,
            allowedMessageIDs: nil,
            limit: 5
        )
        #expect(smallHits.map(\.messageID) == ["valid-inbox-msg"])
        #expect(smallHits.map(\.filename) == ["Z-Valid-Invoice.pdf"])

        // Also verify >400 excluded message IDs (streamed cursor path avoiding SQLite bind-parameter limits).
        var hugeExcluded = smallExcluded
        for i in 0 ..< 450 {
            hugeExcluded.insert("bulk-trash-\(i)")
        }
        let hugeHits = store.searchIndexedAttachments(
            accountID: "acc-gmail",
            query: "Invoice",
            excludedFolderIDs: ["TRASH", "SPAM"],
            excludedMessageIDs: hugeExcluded,
            allowedFolderID: nil,
            allowedMessageIDs: nil,
            limit: 5
        )
        #expect(hugeHits.map(\.messageID) == ["valid-inbox-msg"])
        #expect(hugeHits.map(\.filename) == ["Z-Valid-Invoice.pdf"])
    }
}
