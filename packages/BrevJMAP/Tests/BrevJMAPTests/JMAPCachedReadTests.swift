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
import Testing

@Suite("JMAP cached reads")
struct JMAPCachedReadTests {
    private static let accountID = FakeJMAPServer.account.id
    private static let source = FakeJMAPServer.sourceID

    private static func header(_ index: Int) -> MessageHeader {
        MessageHeader(
            id: "m\(1000 + index)", threadID: "t", folderID: "mb-inbox",
            from: Correspondent(name: nil, email: "post@example.net"), subject: "Faktura", snippet: "",
            // Pairs share a date, so the order also depends on the ID.
            date: Date(timeIntervalSince1970: 1_790_000_000 - Double(index / 2)),
            isRead: true, isFlagged: false, hasAttachments: false
        )
    }

    private static func store(rows: Int) async throws -> SQLiteJMAPAccountStore {
        let store = try SQLiteJMAPAccountStore.inMemory()
        try await store.upsertHeaders((0 ..< rows).map(header), blobIDsByMessageID: [:], accountID: accountID)
        return store
    }

    @Test("offline pages list every cached message once and end without a token", arguments: [100, 120])
    func offlinePaging(rows: Int) async throws {
        let backend = try await FakeJMAPServer().makeBackend(store: Self.store(rows: rows))
        var ids: [String] = []
        var tokens: [String?] = []
        var token: String?
        repeat {
            let page = try await backend.messages(in: FakeJMAPServer.inbox, pageToken: token)
            ids += page.headers.map(\.id)
            token = page.nextPageToken
            tokens.append(token)
        } while token != nil

        #expect(ids == (0 ..< rows).map { Self.header($0).id })
        #expect(tokens == (rows == 100 ? ["cached:50", nil] : ["cached:50", "cached:100", nil]))
        for past in ["cached:\(rows)", "cached:\(Int.max)", "50"] {
            await #expect(throws: MailBackendError.self) {
                try await backend.messages(in: FakeJMAPServer.inbox, pageToken: past)
            }
        }
    }

    @Test("an offline page token goes on at the same place once the account is connected")
    func offlineTokenContinuesOnline() async throws {
        let server = FakeJMAPServer()
        for index in 0 ..< 60 {
            await server.seed(id: "m\(1000 + index)", in: ["mb-inbox"])
        }
        let backend = try await server.makeBackend(store: Self.store(rows: 60))
        let first = try await backend.messages(in: FakeJMAPServer.inbox, pageToken: nil)
        try await backend.connect()

        let second = try await backend.messages(in: FakeJMAPServer.inbox, pageToken: first.nextPageToken)

        #expect(second.headers.map(\.id) == (1050 ..< 1060).map { "m\($0)" })
    }

    @Test("going online in the middle of the list misses no message when the server has another order")
    func offlineTokenWithAnotherOrder() async throws {
        let server = FakeJMAPServer()
        // The server lists by ID. The cache has the last 60 of its 120 messages.
        for index in 0 ..< 120 {
            await server.seed(id: "m\(940 + index)".count == 4 ? "m0\(940 + index)" : "m\(940 + index)", in: ["mb-inbox"])
        }
        let backend = try await server.makeBackend(store: Self.store(rows: 60))
        var page = try await backend.messages(in: FakeJMAPServer.inbox, pageToken: nil)
        var ids = page.headers.map(\.id)
        try await backend.connect()
        while let token = page.nextPageToken {
            page = try await backend.messages(in: FakeJMAPServer.inbox, pageToken: token)
            ids += page.headers.map(\.id)
        }
        #expect(Set(ids).count == 120)
    }

    @Test("a store without an offset query pages the same way")
    func defaultOffsetQuery() async throws {
        let store = try await Self.store(rows: 9)
        let forwarding = ForwardingJMAPStore(store)
        for (limit, offset) in [(3, 0), (3, 7), (3, 9), (0, 0), (3, .max)] {
            let expected = try await store.headers(accountID: Self.accountID, folderID: "mb-inbox", limit: limit, offset: offset)
            let found = try await forwarding.headers(
                accountID: Self.accountID, folderID: "mb-inbox", limit: limit, offset: offset
            )
            #expect(found == expected)
        }
        let picked = try await forwarding.headers(accountID: Self.accountID, folderID: "mb-inbox", ids: ["m1001", "no"])
        #expect(picked.map(\.id) == ["m1001"])
    }

    @Test("a batch of cached headers equals one lookup per message, from memory, disk and unsaved drafts")
    func batchedHeadersEqualSingleLookups() async throws {
        let server = FakeJMAPServer()
        await server.seed(id: "loaded", in: ["mb-drafts"])
        let store = try SQLiteJMAPAccountStore.inMemory()
        let backend = server.makeBackend(store: store)
        try await backend.connect()
        _ = try await backend.messages(in: FakeJMAPServer.drafts, pageToken: nil)
        try await store.upsertHeaders(
            [MessageHeader(
                id: "stored", threadID: "t", folderID: "mb-drafts", from: Correspondent(name: nil, email: "a@example.org"),
                subject: "Stored", snippet: "", date: .now, isRead: true, isFlagged: false, hasAttachments: false
            )],
            blobIDsByMessageID: [:], accountID: Self.accountID
        )
        await server.failRequests { _ in throw JMAPError.networkFailure }
        let unsaved = Draft(id: UUID().uuidString, to: [], subject: "Unsaved", htmlBody: "<p>Hei</p>")
        _ = try? await backend.save(draft: unsaved)

        let ids = ["loaded", "stored", unsaved.id, "unknown", "loaded", ""]
        for folder in ["mb-drafts", "mb-inbox"] {
            let batch = await backend.cachedMessageHeaders(messageIDs: ids, folderID: folder)
            var single: [String: MessageHeader] = [:]
            for id in ids {
                single[id] = await backend.cachedMessageHeader(messageID: id, folderID: folder)
            }
            #expect(batch == single)
            #expect(batch.count == (folder == "mb-drafts" ? 3 : 0))
        }
    }

    @Test("the least recently read values go first, and one over the limit is never kept")
    func byteLimitedCache() {
        var cache = JMAPByteLimitedCache<Data>(maxBytes: 10, size: \.count)
        cache.insert(Data(count: 4), for: "a")
        cache.insert(Data(count: 4), for: "b")
        #expect(cache.value(for: "a") != nil)
        cache.insert(Data(count: 4), for: "c")
        #expect(cache.value(for: "b") == nil)
        #expect(cache.value(for: "a") != nil)
        cache.insert(Data(count: 6), for: "a")
        #expect(cache.bytes == 10)
        cache.insert(Data(count: 11), for: "c")
        #expect(cache.value(for: "c") == nil)
        #expect(cache.bytes == 6)
        cache.remove("a")
        #expect(cache.bytes == 0)
    }

    @Test("mail that no longer fits in memory still opens, offline from the store and online without one",
          arguments: [true, false])
    func evictedMailStillOpens(hasStore: Bool) async throws {
        let server = FakeJMAPServer()
        let ids = (0 ..< 5).map { "m\($0)" }
        for id in ids {
            await server.seed(id: id, in: ["mb-inbox"])
            await server.setContent(of: id, html: "<p>\(id) \(String(repeating: "x", count: 2000))</p>", file: Data(id.utf8))
        }
        let store = hasStore ? try SQLiteJMAPAccountStore.inMemory() : nil
        // Holds one message of each kind.
        let backend = server.makeBackend(store: store, maxCachedBytes: 4000)
        try await backend.connect()
        var opened: [String: MessageBody] = [:]
        for id in ids {
            opened[id] = try await backend.body(for: id)
            _ = try await backend.rawMessageData(for: id)
        }
        let draft = Draft(id: UUID().uuidString, to: [], subject: "Unsaved", htmlBody: "<p>Mine</p>")
        await server.failRequests { _ in throw JMAPError.networkFailure }
        _ = try? await backend.save(draft: draft)
        if !hasStore { await server.failRequests(nil) }

        for id in ids {
            #expect(try await backend.body(for: id) == opened[id])
            #expect(try await backend.rawSource(for: id).hasPrefix("<p>\(id) "))
            #expect(await (backend.cachedBody(for: id, sourceID: Self.source) != nil))
            let attachment = try #require(opened[id]?.attachments.first)
            #expect(try await backend.downloadAttachment(attachment) == Data(id.utf8))
        }
        #expect(try await backend.draft(for: draft.id)?.htmlBody == "<p>Mine</p>")
        #expect(await backend.unsyncedChangeCount() == 1)
        #expect(await backend.cachedBody(for: ids[0], sourceID: Self.source) == (hasStore ? opened[ids[0]] : nil))
    }
}

/// Forwards what the protocol requires, so its default implementations are used for the rest. Can fail the next
/// writes of a kind once each.
final class ForwardingJMAPStore: JMAPAccountStore, @unchecked Sendable {
    /// A write that `failNext` can fail.
    enum Write: Hashable { case emailChanges, mailboxChanges, replaceMailboxes, clearHeaders, folderHeaders }

    struct WriteFailure: Error {}

    private let base: SQLiteJMAPAccountStore
    private let lock = NSLock()
    private var failing: Set<Write> = []

    init(_ base: SQLiteJMAPAccountStore) { self.base = base }

    func failNext(_ write: Write) { lock.withLock { _ = failing.insert(write) } }

    private func check(_ write: Write) throws {
        if lock.withLock({ failing.remove(write) }) != nil { throw WriteFailure() }
    }

    func accountState(accountID: String) async throws -> JMAPAccountSyncState? {
        try await base.accountState(accountID: accountID)
    }

    func saveAccountState(_ state: JMAPAccountSyncState) async throws { try await base.saveAccountState(state) }

    func mailboxes(accountID: String) async throws -> [JMAPMailbox] { try await base.mailboxes(accountID: accountID) }

    func replaceMailboxes(_ mailboxes: [JMAPMailbox], mailboxState: String?, accountID: String) async throws {
        try check(.replaceMailboxes)
        try await base.replaceMailboxes(mailboxes, mailboxState: mailboxState, accountID: accountID)
    }

    func applyMailboxChanges(
        accountID: String, newMailboxState: String?, upsertedMailboxes: [JMAPMailbox], destroyedIDs: [String]
    ) async throws {
        try check(.mailboxChanges)
        try await base.applyMailboxChanges(
            accountID: accountID, newMailboxState: newMailboxState, upsertedMailboxes: upsertedMailboxes,
            destroyedIDs: destroyedIDs
        )
    }

    func headers(accountID: String, folderID: String, limit: Int?, since: Date?) async throws -> [MessageHeader] {
        try await base.headers(accountID: accountID, folderID: folderID, limit: limit, since: since)
    }

    func header(accountID: String, folderID: String, messageID: String) async throws -> MessageHeader? {
        try await base.header(accountID: accountID, folderID: folderID, messageID: messageID)
    }

    func blobID(accountID: String, messageID: String) async throws -> String? {
        try await base.blobID(accountID: accountID, messageID: messageID)
    }

    func conversationHeaders(accountID: String, threadID: String) async throws -> [MessageHeader] {
        try await base.conversationHeaders(accountID: accountID, threadID: threadID)
    }

    func searchCachedHeaders(accountID: String, query: SearchQuery) async throws -> [MessageHeader] {
        try await base.searchCachedHeaders(accountID: accountID, query: query)
    }

    func replaceFolderHeaders(
        _ headers: [MessageHeader], blobIDsByMessageID: [String: String], serverReceivedAtByMessageID: [String: Date],
        accountID: String, folderID: String
    ) async throws {
        try check(.folderHeaders)
        try await base.replaceFolderHeaders(
            headers, blobIDsByMessageID: blobIDsByMessageID, serverReceivedAtByMessageID: serverReceivedAtByMessageID,
            accountID: accountID, folderID: folderID
        )
    }

    func upsertHeaders(
        _ headers: [MessageHeader], blobIDsByMessageID: [String: String], serverReceivedAtByMessageID: [String: Date],
        accountID: String, pruneFolderID: String?, pruneStrictlyNewerThanServerReceivedAt cutoff: Date?
    ) async throws {
        try await base.upsertHeaders(
            headers, blobIDsByMessageID: blobIDsByMessageID, serverReceivedAtByMessageID: serverReceivedAtByMessageID,
            accountID: accountID, pruneFolderID: pruneFolderID, pruneStrictlyNewerThanServerReceivedAt: cutoff
        )
    }

    func removeMessages(accountID: String, messageIDs: [String]) async throws -> [String: [String]] {
        try await base.removeMessages(accountID: accountID, messageIDs: messageIDs)
    }

    func clearAllHeaders(accountID: String) async throws {
        try check(.clearHeaders)
        try await base.clearAllHeaders(accountID: accountID)
    }

    func updateHeaders(
        accountID: String, messageIDs: [String], mutate: @Sendable (inout MessageHeader) -> Void
    ) async throws -> [String] {
        try await base.updateHeaders(accountID: accountID, messageIDs: messageIDs, mutate: mutate)
    }

    func moveHeaders(accountID: String, messageIDs: [String], toFolderID: String) async throws -> [String: [String]] {
        try await base.moveHeaders(accountID: accountID, messageIDs: messageIDs, toFolderID: toFolderID)
    }

    func copyHeaders(accountID: String, messageIDs: [String], toFolderID: String) async throws {
        try await base.copyHeaders(accountID: accountID, messageIDs: messageIDs, toFolderID: toFolderID)
    }

    func applyEmailChanges(
        accountID: String, newEmailState: String?, upsertedEmails: [JMAPEmailCacheUpsert], destroyedIDs: [String]
    ) async throws {
        try check(.emailChanges)
        try await base.applyEmailChanges(
            accountID: accountID, newEmailState: newEmailState, upsertedEmails: upsertedEmails, destroyedIDs: destroyedIDs
        )
    }

    func body(accountID: String, messageID: String) async throws -> MessageBody? {
        try await base.body(accountID: accountID, messageID: messageID)
    }

    func saveBody(_ body: MessageBody, accountID: String) async throws {
        try await base.saveBody(body, accountID: accountID)
    }

    func rawSource(accountID: String, messageID: String) async throws -> Data? {
        try await base.rawSource(accountID: accountID, messageID: messageID)
    }

    func saveRawSource(_ data: Data, accountID: String, messageID: String) async throws {
        try await base.saveRawSource(data, accountID: accountID, messageID: messageID)
    }

    func removeAccount(accountID: String) async throws { try await base.removeAccount(accountID: accountID) }

    func cachedMessageCount(accountID: String) async throws -> Int {
        try await base.cachedMessageCount(accountID: accountID)
    }

    func cacheSizeBytes(accountID: String) async throws -> Int { try await base.cacheSizeBytes(accountID: accountID) }
}
