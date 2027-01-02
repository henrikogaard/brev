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
import Testing

@Suite("Gmail label counts")
struct GmailLabelCountTests {
    private static let accountID = "acct"
    private static let labels = ["INBOX", "UNREAD", "STARRED", "TRASH", "SPAM", "a", "b"]

    private let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("brev-label-counts-\(UUID().uuidString)").appendingPathComponent("gmail.sqlite")

    private func remove() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    private func makeStore(_ messages: [GmailMessage] = []) async throws -> SQLiteGmailAccountStore {
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        if !messages.isEmpty { try await store.replaceSnapshot(Self.snapshot(messages)) }
        return store
    }

    private static func snapshot(_ messages: [GmailMessage]) -> GmailAccountSnapshot {
        GmailAccountSnapshot(
            accountID: accountID, state: GmailAccountState(accountID: accountID, emailAddress: "a@example.com"),
            labels: labels.map { GmailLabel(id: $0, name: $0) }, messages: messages
        )
    }

    /// What a store that has cached nothing makes of the same file.
    private func recounted() async throws -> [String: GmailLabelCount] {
        try await makeStore().labelCounts(accountID: Self.accountID)
    }

    @Test("storing content keeps the counts, and a change adjusts them without counting again")
    func countsOnce() async throws {
        defer { remove() }
        let store = try await makeStore([
            GmailMessage(id: "m1", labelIDs: ["INBOX", "UNREAD"]), GmailMessage(id: "m2", labelIDs: ["INBOX", "a"])
        ])
        let first = try await store.labelCounts(accountID: Self.accountID)
        try await store.storeBody(MessageBody(messageID: "m1", plainText: "Text"), accountID: Self.accountID)
        try await store.storeRawSource("raw", accountID: Self.accountID, messageID: "m1")
        try await store.storeRawMessageData(Data([1]), accountID: Self.accountID, messageID: "m1")
        try await store.storeAttachment(Data([1]), accountID: Self.accountID, attachmentID: "file")
        try await store.setStagedDraft(GmailStagedDraft(draft: Draft(id: "d")), accountID: Self.accountID)
        try await store.apply(GmailStoreDelta(accountID: Self.accountID, historyID: "2", lastDeltaSyncAt: Date()))
        #expect(try await store.labelCounts(accountID: Self.accountID) == first)

        try await store.apply(GmailStoreDelta(accountID: Self.accountID, upsertedMessages: [
            GmailMessage(id: "m1", labelIDs: ["INBOX"]), GmailMessage(id: "m2", labelIDs: ["TRASH"]),
            GmailMessage(id: "m3", labelIDs: [])
        ]))
        let changed = try await store.labelCounts(accountID: Self.accountID)
        #expect(changed == [
            "INBOX": GmailLabelCount(unread: 0, total: 1), "TRASH": GmailLabelCount(unread: 0, total: 1),
            "ALL_MAIL": GmailLabelCount(unread: 0, total: 2)
        ])
        #expect(store.labelCountScanCount() == 1)
        #expect(try await recounted() == changed)
    }

    @Test("moving labeled mail to Trash or Spam and back adjusts the counts of its labels", arguments: ["TRASH", "SPAM"])
    func hiddenMail(hidingLabel: String) async throws {
        defer { remove() }
        let labeled = GmailMessage(id: "m1", labelIDs: ["a", "b", "UNREAD"])
        let store = try await makeStore([labeled, GmailMessage(id: "m2", labelIDs: ["a"])])
        let first = try await store.labelCounts(accountID: Self.accountID)
        #expect(first["a"] == GmailLabelCount(unread: 1, total: 2))

        try await store.apply(GmailStoreDelta(accountID: Self.accountID, upsertedMessages: [
            GmailMessage(id: "m1", labelIDs: ["a", "b", "UNREAD", hidingLabel])
        ]))
        let hidden = try await store.labelCounts(accountID: Self.accountID)
        #expect(hidden == [
            "a": GmailLabelCount(unread: 0, total: 1), hidingLabel: GmailLabelCount(unread: 1, total: 1),
            "ALL_MAIL": GmailLabelCount(unread: 0, total: 1)
        ])
        #expect(try await recounted() == hidden)

        try await store.apply(GmailStoreDelta(accountID: Self.accountID, upsertedMessages: [labeled]))
        #expect(try await store.labelCounts(accountID: Self.accountID) == first)
        #expect(store.labelCountScanCount() == 1)
    }

    @Test("a change by another store on the same file is counted, also right before a change here")
    func otherStore() async throws {
        defer { remove() }
        let store = try await makeStore([GmailMessage(id: "m1", labelIDs: ["INBOX"])])
        let other = try await makeStore()
        _ = try await store.labelCounts(accountID: Self.accountID)
        _ = try await other.labelCounts(accountID: Self.accountID)
        try await other.apply(GmailStoreDelta(
            accountID: Self.accountID, upsertedMessages: [GmailMessage(id: "m2", labelIDs: ["INBOX", "UNREAD"])]
        ))
        try await store.apply(GmailStoreDelta(
            accountID: Self.accountID, upsertedMessages: [GmailMessage(id: "m3", labelIDs: ["INBOX"])]
        ))
        for each in [store, other] {
            #expect(try await each.labelCounts(accountID: Self.accountID)["INBOX"] == GmailLabelCount(unread: 1, total: 3))
        }
    }

    @Test("a failed change, a removed label, a new snapshot and a removed account leave the counts exact")
    func otherWrites() async throws {
        defer { remove() }
        let messages = [
            GmailMessage(id: "m1", labelIDs: ["INBOX", "a", "UNREAD"]), GmailMessage(id: "m2", labelIDs: ["a", "b"])
        ]
        let store = try await makeStore(messages)
        let first = try await store.labelCounts(accountID: Self.accountID)
        await #expect(throws: GmailAccountStoreError.self) {
            try await store.apply(GmailStoreDelta(accountID: Self.accountID, upsertedMessages: [
                GmailMessage(id: "m2", labelIDs: ["INBOX"]), GmailMessage(id: "m3", labelIDs: ["unknown"])
            ]))
        }
        #expect(try await store.labelCounts(accountID: Self.accountID) == first)
        try await store.removeCachedContent(accountID: Self.accountID, messageIDs: ["m1"])
        #expect(try await store.labelCounts(accountID: Self.accountID) == first)
        try await store.apply(GmailStoreDelta(accountID: Self.accountID, removedLabelIDs: ["a"]))
        #expect(try await store.labelCounts(accountID: Self.accountID)["a"] == nil)
        #expect(try await store.labelCounts(accountID: Self.accountID) == recounted())
        try await store.replaceSnapshot(Self.snapshot(messages))
        #expect(try await store.labelCounts(accountID: Self.accountID) == first)
        try await store.removeAccount(accountID: Self.accountID)
        #expect(try await store.labelCounts(accountID: Self.accountID).isEmpty)
    }

    @Test("counts stay exact while two stores change the same mailbox at once")
    func concurrentStores() async throws {
        defer { remove() }
        let store = try await makeStore((0 ..< 60).map { GmailMessage(id: "m\($0)", labelIDs: ["INBOX", "UNREAD"]) })
        let other = try await makeStore()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, writer) in [store, store, other].enumerated() {
                group.addTask {
                    var random = SplitMix(state: UInt64(index + 1))
                    for _ in 0 ..< 60 {
                        let changed = (0 ..< Int.random(in: 1 ... 5, using: &random)).map { _ in
                            GmailMessage(id: "m\(Int.random(in: 0 ..< 80, using: &random))",
                                         labelIDs: Self.labels.filter { _ in Bool.random(using: &random) })
                        }
                        try await writer.apply(GmailStoreDelta(
                            accountID: Self.accountID, upsertedMessages: changed,
                            removedMessageIDs: Bool.random(using: &random) ? ["m\(Int.random(in: 0 ..< 80, using: &random))"] : []
                        ))
                        _ = try await writer.labelCounts(accountID: Self.accountID)
                    }
                }
            }
            try await group.waitForAll()
        }
        let expected = try await recounted()
        #expect(try await store.labelCounts(accountID: Self.accountID) == expected)
        #expect(try await other.labelCounts(accountID: Self.accountID) == expected)
        // From here on only one store writes, so its counts follow without counting again.
        let scans = store.labelCountScanCount()
        try await store.apply(GmailStoreDelta(accountID: Self.accountID, removedMessageIDs: (0 ..< 80).map { "m\($0)" }))
        #expect(try await store.labelCounts(accountID: Self.accountID).isEmpty)
        #expect(store.labelCountScanCount() == scans)
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }
}
